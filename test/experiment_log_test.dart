import 'dart:convert';
import 'dart:io';

import 'package:coffe_class/services/experiment_log.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory directory;

  setUp(() async {
    directory = await Directory.systemTemp.createTemp('coffee-log-v206-');
  });

  tearDown(() async {
    await directory.delete(recursive: true);
  });

  test(
    'two runs append to the same v2.0.6 history and installation ID',
    () async {
      final first = await ExperimentLog.open(directory);
      await first.append(<String, Object?>{
        'sample_id': 'lote-a',
        'valid_triplet': true,
      });
      final reopened = await ExperimentLog.open(directory);
      expect(reopened.deviceId, first.deviceId);
      await reopened.append(<String, Object?>{'sample_id': 'lote-b'});
      final data =
          jsonDecode(await reopened.file.readAsString()) as List<dynamic>;
      expect(
        data.map((dynamic e) => (e as Map)['sample_id']).toList(),
        <String>['lote-a', 'lote-b'],
      );
      expect(data.map((dynamic e) => (e as Map)['device_id']).toSet(), <String>{
        first.deviceId,
      });
    },
  );

  test(
    'v2.0.6 preserves v2.0.5 acquisitions and the installation ID',
    () async {
      final previous = File('${directory.path}/${ExperimentLog.v205Filename}');
      final older = File('${directory.path}/${ExperimentLog.v204Filename}');
      const archived = {
        'sample_id': 'from-v205',
        'version': '2.0.5',
        'device_id': 'test-installation',
        'fusion': {
          'baseline': {
            'uniform': {'label': 'Duro'},
          },
        },
      };
      final contents = jsonEncode([archived]);
      await previous.writeAsString(contents);
      await older.writeAsString('[{"sample_id":"from-v204"}]');
      await File(
        '${directory.path}/${ExperimentLog.idFilename}',
      ).writeAsString('test-installation');
      final log = await ExperimentLog.open(directory);
      expect(log.deviceId, 'test-installation');
      expect(jsonDecode(log.export()), [archived]);
      await log.append({'sample_id': 'new-lot', 'version': '2.0.6'});
      expect(await previous.readAsString(), contents);
      expect((jsonDecode(log.export()) as List).first, archived);
    },
  );

  test('migrates v2.0.1 records and retains the previous file', () async {
    final previous = File(
      '${directory.path}/${ExperimentLog.previousFilename}',
    );
    const contents =
        '[{"sample_id":"old","version":"2.0.1","captured_frame_count":3}]';
    await previous.writeAsString(contents);
    final log = await ExperimentLog.open(directory);
    final records = jsonDecode(await log.file.readAsString()) as List;
    expect((records.single as Map)['device_id'], log.deviceId);
    expect(records.single['version'], '2.0.1');
    expect(records.single['captured_frame_count'], 3);
    expect(await previous.readAsString(), contents);
  });

  test('delayed Enhanced updates the same persisted acquisition', () async {
    final log = await ExperimentLog.open(directory);
    final index = await log.append({
      'version': '2.0.6',
      'sample_id': 'lote-a',
      'valid_triplet': true,
      'timestamp_utc': '2026-11-19T12:00:00Z',
      'preprocessing_profiles': ['baseline'],
    });
    await expectLater(
      log.addComparison(index, frames: [], fusion: {}),
      throwsStateError,
    );
    expect(
      (jsonDecode(log.export()) as List).single['preprocessing_profiles'],
      ['baseline'],
    );
    final frames = List.generate(
      3,
      (_) => <String, Object?>{
        'baseline': [1, 0, 0, 0, 0],
        'enhanced': [0, 1, 0, 0, 0],
      },
    );
    final fusion = <String, Object?>{'baseline': 'Duro', 'enhanced': 'Mole'};
    await log.addComparison(index, frames: frames, fusion: fusion);

    final reopened = await ExperimentLog.open(directory);
    final entry = (jsonDecode(reopened.export()) as List).single;
    expect(entry['sample_id'], 'lote-a');
    expect(entry['timestamp_utc'], '2026-11-19T12:00:00Z');
    expect(entry['enhanced_execution'], 'after_capture');
    expect(entry['frames'], frames);
    expect(entry['fusion'], fusion);
  });

  test('migrates v2.0 history to v2.0.6 without deleting older file', () async {
    final legacy = File('${directory.path}/${ExperimentLog.legacyFilename}');
    await legacy.writeAsString('[{"sample_id":"from-v2"}]');
    final log = await ExperimentLog.open(directory);
    expect(log.length, 1);
    expect(await legacy.exists(), true);
    expect(await log.file.exists(), true);
    expect((jsonDecode(log.export()) as List).single['sample_id'], 'from-v2');
  });

  test('unreadable JSON stays untouched and blocks new acquisition', () async {
    final file = File('${directory.path}/${ExperimentLog.filename}');
    const broken = '[{"sample_id":';
    await file.writeAsString(broken);
    await expectLater(ExperimentLog.open(directory), throwsFormatException);
    expect(await file.readAsString(), broken);
  });

  test('pre-existing nonempty device ID remains stable', () async {
    final id = File('${directory.path}/${ExperimentLog.idFilename}');
    await id.writeAsString('anonymous-lab-device-id');
    final log = await ExperimentLog.open(directory);
    expect(log.deviceId, 'anonymous-lab-device-id');
  });
}
