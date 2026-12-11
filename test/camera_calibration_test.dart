import 'dart:convert';
import 'dart:io';

import 'package:coffe_class/services/camera_calibration.dart';
import 'package:coffe_class/services/color_calibration.dart';
import 'package:coffe_class/services/colorchecker_reference.dart';
import 'package:flutter_test/flutter_test.dart';

Scores scores(int winner, [double confidence = .80]) => List.generate(
  calibrationClasses,
  (label) => label == winner ? confidence : (1 - confidence) / 4,
);

CameraCalibration fitSession() {
  var session = CameraCalibration();
  for (var label = 0; label < calibrationClasses; label++) {
    final wrong = scores((label + 1) % calibrationClasses);
    for (var i = 0; i < minimumLotsPerClass; i++) {
      session = session.add(
        CalibrationLot('fit-$label-$i', label, [
          wrong,
          scores(label, .55),
          scores(label, .60),
          scores(label, .85),
          wrong,
        ]),
      );
    }
  }
  return session;
}

CameraCalibration withValidation(
  CameraCalibration session, {
  int wins = 25,
  bool lostClass = false,
}) {
  for (var label = 0; label < calibrationClasses; label++) {
    final correct = scores(label);
    final wrong = scores((label + 1) % calibrationClasses);
    for (var i = 0; i < minimumLotsPerClass; i++) {
      final loser = label * minimumLotsPerClass + i < wins;
      final regress = lostClass && label == 0;
      final reference = loser && !regress ? wrong : correct;
      session = session.add(
        CalibrationLot('validation-$label-$i', label, [
          reference,
          reference,
          regress ? wrong : correct,
        ]),
      );
    }
  }
  return session;
}

void main() {
  test(
    'chart modes validate separately and preserve legacy luminance',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'coffee-chart-profile-',
      );
      addTearDown(() => directory.delete(recursive: true));
      const reference = ColorCheckerReference.classic2014OrLater;
      final original = await CalibrationStore.open(directory, 'model-1');
      final legacy = withValidation(fitSession().freeze()).finish();
      await original.save('0', legacy);
      final labelNames = [
        CalibrationType.whiteBalance,
        CalibrationType.colorChecker,
      ];
      for (final type in labelNames) {
        final fresh = original.session('0', type);
        expect(fresh.canRegister, false);
        final correction = fitColorChecker(
          type: type,
          reference: reference,
          light: 'LED',
          measured: reference.lab.map(referenceLinearRgb).toList(),
        );
        final session = CameraCalibration(type: type, chart: correction);
        expect(session.canRegister, true);
        expect(session.canFreeze, false);
        expect(() => session.freeze(), throwsStateError);
        expect(() => session.finish(), throwsStateError);
        await original.save('0', session, type: type);
        expect(original.profile('0', type), isNull);
        final validated = withValidation(session).finish();
        await original.save('0', validated, type: type);
        expect(validated.validation.length, 25);
        expect(validated.fit, isEmpty);
      }
      final reopened = await CalibrationStore.open(directory, 'model-1');
      final wb = reopened.profile('0', CalibrationType.whiteBalance)!;
      final full = reopened.profile('0', CalibrationType.colorChecker)!;
      expect(wb.toJson()['id'], isNot(full.toJson()['id']));
      expect(full.chart!.light, 'LED');
      expect(reopened.profile('1', CalibrationType.colorChecker), isNull);
      expect(reopened.profile('0')!.strength, .75);
      await reopened.save('0', null, type: CalibrationType.whiteBalance);
      expect(reopened.profile('0', CalibrationType.whiteBalance), isNull);
      expect(reopened.profile('0', CalibrationType.colorChecker), isNotNull);
      expect(reopened.profile('0'), isNotNull);
    },
  );

  test('all classes must be present and averaging counts only one triplet', () {
    final sample = List.generate(calibrationStrengths.length, (i) => scores(i));
    final averaged = averageCalibrationScores([sample, sample, sample]);
    for (var i = 0; i < sample.length; i++) {
      for (var label = 0; label < calibrationClasses; label++) {
        expect(averaged[i][label], closeTo(sample[i][label], 1e-12));
      }
    }
    expect(() => averageCalibrationScores([sample]), throwsArgumentError);
    final lots = fitSession().fit;
    final incomplete = CameraCalibration(
      fit: lots.take(lots.length - 1).toList(),
    );
    expect(incomplete.canFreeze, false);
    expect(incomplete.freeze, throwsStateError);
  });

  test('known-class log loss selects and locks fit before validation', () {
    final fitting = fitSession();
    final frozen = fitting.freeze();
    expect(fitting.balancedLoss(3), lessThan(fitting.balancedLoss(2)));
    expect(calibrationStrengths[frozen.candidate!], .75);
    expect(frozen.freeze, throwsStateError);
    expect(frozen.finish, throwsStateError);
    final duplicate = normalizeLotId('  FIT-0-0 ');
    expect(
      () => frozen.add(CalibrationLot(duplicate, 0, List.filled(3, scores(0)))),
      throwsStateError,
    );
    expect(
      () => frozen.add(CalibrationLot('new', 0, List.filled(5, scores(0)))),
      throwsFormatException,
    );
  });

  test('approves a validated improvement and freezes the final report', () {
    final finished = withValidation(fitSession().freeze()).finish();
    final report = finished.report!;
    expect(report.approved, true);
    expect(report.calibrated.macroF1, 1);
    expect(report.calibrated.accuracy, 1);
    expect(report.baselineP, closeTo(1 / 33554432, 1e-14));
    expect(report.enhancedP, closeTo(report.baselineP, 1e-14));
    expect(report.calibrated.recall, List.filled(5, 1));
    expect(finished.finish, throwsStateError);
    expect(
      () => finished.add(CalibrationLot('new', 0, List.filled(3, scores(0)))),
      throwsStateError,
    );
  });

  test(
    'blocks a non-significant gain and a significant gain with recall loss',
    () {
      final frozen = fitSession().freeze();
      final inconclusive = withValidation(frozen, wins: 4).finish().report!;
      expect(
        inconclusive.calibrated.macroF1,
        greaterThan(inconclusive.baseline.macroF1),
      );
      expect(inconclusive.baselineP, closeTo(.0625, 1e-12));
      expect(inconclusive.approved, false);
      final regression = withValidation(
        frozen,
        lostClass: true,
      ).finish().report!;
      expect(regression.baselineP, lessThan(.025));
      expect(regression.calibrated.recall[0], 0);
      expect(regression.approved, false);
    },
  );

  test(
    'persists sessions and scopes approved profiles to camera and model',
    () async {
      final directory = await Directory.systemTemp.createTemp(
        'coffee-calibration-',
      );
      addTearDown(() => directory.delete(recursive: true));
      final store = await CalibrationStore.open(directory, 'model-1');
      final frozen = fitSession().freeze();
      await store.save('0', frozen);
      var reopened = await CalibrationStore.open(directory, 'model-1');
      expect(reopened.session('0').fit.length, 25);
      expect(reopened.profile('0'), isNull);
      await reopened.save('0', withValidation(frozen).finish());
      await reopened.save('1', fitSession());
      reopened = await CalibrationStore.open(directory, 'model-1');
      final profile = reopened.profile('0')!;
      expect(profile.strength, .75);
      expect(profile.toJson()['camera_id'], '0');
      expect(reopened.profile('1'), isNull);
      final otherModel = await CalibrationStore.open(directory, 'model-2');
      expect(otherModel.session('0').fit, isEmpty);
      expect(otherModel.profile('0'), isNull);
      await reopened.save('0', null);
      expect(reopened.profile('0'), isNull);
      expect(reopened.session('1').fit.length, 25);
      expect(jsonDecode(await reopened.file.readAsString()), hasLength(1));
    },
  );
}
