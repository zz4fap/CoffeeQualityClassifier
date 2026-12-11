import 'dart:convert';
import 'dart:io';
import 'dart:math';

/// Persistent experimental records for one app installation.
///
/// The anonymous device ID identifies the installation, never the camera
/// (different devices may both expose a camera named "Camera 0").
/// A failed JSON read is fatal: do not overwrite valuable history with [].
class ExperimentLog {
  ExperimentLog._(this.file, this.deviceId, this._entries);

  final File file;
  final String deviceId;
  List<Map<String, Object?>> _entries;

  static const JsonEncoder _encoder = JsonEncoder.withIndent('  ');
  static const String filename = 'coffee_class_v206_experiment.json';
  static const String v205Filename = 'coffee_class_v205_experiment.json';
  static const String v204Filename = 'coffee_class_v204_experiment.json';
  static const String v203Filename = 'coffee_class_v203_experiment.json';
  static const String v202Filename = 'coffee_class_v202_experiment.json';
  static const String previousFilename = 'coffee_class_v201_experiment.json';
  static const String legacyFilename = 'coffee_class_v2_experiment.json';
  static const String idFilename = 'coffee_class_v2_device_id';

  static Future<ExperimentLog> open(Directory directory) async {
    await directory.create(recursive: true);
    final target = File('${directory.path}/$filename');
    final previous = File('${directory.path}/$previousFilename');
    final legacy = File('${directory.path}/$legacyFilename');
    final idFile = File('${directory.path}/$idFilename');

    // Prefer the newest history and preserve the original when migrating.
    File? source;
    for (final candidate in [
      target,
      File('${directory.path}/$v205Filename'),
      File('${directory.path}/$v204Filename'),
      File('${directory.path}/$v203Filename'),
      File('${directory.path}/$v202Filename'),
      previous,
      legacy,
    ]) {
      if (await candidate.exists()) {
        source = candidate;
        break;
      }
    }
    final entries = source == null
        ? <Map<String, Object?>>[]
        : await _readEntries(source);

    String deviceId;
    if (await idFile.exists()) {
      deviceId = (await idFile.readAsString()).trim();
      if (deviceId.isEmpty) {
        throw const FormatException('Stored installation device_id is empty');
      }
    } else {
      final secure = Random.secure();
      deviceId = List<String>.generate(
        16,
        (_) => secure.nextInt(256).toRadixString(16).padLeft(2, '0'),
      ).join();
      await _writeAtomically(idFile, deviceId);
    }

    var needsWrite = source != null && source.path != target.path;
    for (final entry in entries) {
      final previous = entry['device_id'];
      if (previous is! String || previous.trim().isEmpty) {
        entry['device_id'] = deviceId;
        needsWrite = true;
      }
    }
    if (needsWrite) {
      await _writeAtomically(target, _encoder.convert(entries));
    }
    return ExperimentLog._(target, deviceId, entries);
  }

  static Future<List<Map<String, Object?>>> _readEntries(File file) async {
    final dynamic raw;
    try {
      raw = jsonDecode(await file.readAsString());
    } on FormatException {
      rethrow;
    }
    if (raw is! List) {
      throw FormatException('Expected a JSON array in ${file.path}');
    }
    return <Map<String, Object?>>[
      for (final item in raw)
        if (item is Map<String, dynamic>)
          Map<String, Object?>.from(item)
        else
          throw FormatException('Invalid log entry in ${file.path}'),
    ];
  }

  bool get isEmpty => _entries.isEmpty;
  int get length => _entries.length;
  String export() => _encoder.convert(_entries);

  Future<int> append(Map<String, Object?> event) async {
    final updated = <Map<String, Object?>>[
      ..._entries,
      <String, Object?>{...event, 'device_id': deviceId},
    ];
    await _writeAtomically(file, _encoder.convert(updated));
    _entries = updated;
    return updated.length - 1;
  }

  /// Adds delayed inference to the original capture, in a single atomic write.
  Future<void> addComparison(
    int index, {
    required List<Map<String, Object?>> frames,
    required Map<String, Object?> fusion,
  }) async {
    final entry = _entries[index];
    if (entry['version'] != '2.0.6' ||
        entry['valid_triplet'] != true ||
        frames.length != 3 ||
        frames.any((frame) => frame['enhanced'] == null)) {
      throw StateError('Aquisição indisponível para comparação');
    }
    final updated = [..._entries];
    updated[index] = {
      ...entry,
      'preprocessing_profiles': [
        'baseline',
        'enhanced',
        if (entry['calibration_profile'] != null) 'calibrated',
      ],
      'enhanced_execution': 'after_capture',
      'frames': frames,
      'fusion': fusion,
    };
    await _writeAtomically(file, _encoder.convert(updated));
    _entries = updated;
  }

  static Future<void> _writeAtomically(File file, String contents) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(contents, flush: true);
    await temp.rename(file.path);
  }
}
