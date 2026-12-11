#!/usr/bin/env python3
"""Offline structural/regression audit: not a Dart/Kotlin build or device test."""
from pathlib import Path
import hashlib
import json

ROOT = Path(__file__).resolve().parents[1]
EXPECTED_MODEL_SHA = '734375ec6655d4e2cf702381c42b8908838fa5012cda6848e7c9b362d7962d6b'
assert hashlib.sha256((ROOT / 'assets/model.tflite').read_bytes()).hexdigest() == EXPECTED_MODEL_SHA
assert (ROOT / 'assets/labels.txt').read_text(encoding='utf-8').splitlines() == [
    'Duro', 'Mole', 'RioZona', 'Riado', 'Rio']
assert 'version: 2.0.6+209' in (ROOT / 'pubspec.yaml').read_text()
policy = json.loads((ROOT / 'assets/quality_policy.json').read_text())
if policy['validated']:
    record = policy.get('validation', {})
    metrics = record.get('independent_metrics', {})
    assert record.get('independent_sample_count', 0) >= 60
    assert record.get('id')
    assert metrics.get('false_reject_rate', 1) <= 0.10
    assert metrics.get('bad_image_detection_rate', 0) >= 0.40
    assert record.get('accepted') is True
else:
    print('Quality policy remains UNVALIDATED; strict rejection stays disabled.')

def source(filename):
    return (ROOT / filename).read_text(encoding='utf-8')

def requires(filename, *markers):
    text = source(filename)
    for marker in markers:
        assert marker in text, f'{filename}: missing {marker!r}'
    return text

main = requires('lib/main.dart', 'AndroidView(', 'NativeCamera2',
                'QualityPolicy.fromAsset', 'minInterCapture',
                'Duration(milliseconds: 2000)', 'sensor_timestamp_ns',
                'observed_sensor_exposure_interval_ms', 'device_id',
                'ExperimentLog.open', 'await log.append(entry)',
                'SwitchListTile(', 'runEnhanced: runEnhanced', 'await log.addComparison(',
                'didChangeAppLifecycleState', '_captureGuard?.cancel()',
                '_scheduleNativeRelease()', 'on AcquisitionInterrupted',
                "'fusion':", 'failure_reason',
                'max_retakes_per_frame', 'FusionMethod.uniform',
                'Votação por maioria', 'Peso pela qualidade da foto',
                'Tipo de calibração', 'Fotografar ColorChecker', 'predictChart')
assert '_experimentLog.add(' not in main
requires('lib/services/camera_calibration.dart', 'minimumLotsPerClass = 5',
         'balancedLoss', '_pairedPValue', 'class CalibrationStore')
requires('lib/main.dart', 'Calibrar câmera', 'Usar perfil calibrado', 'calibration_profile')
assert 'cameraReady && !_busy' not in main
classifier = requires('lib/services/classifier_service.dart',
    'TensorType.float32', 'ImagePipeline.measureBeforeResize(oriented)',
    'FusionMethod.entropyWeighted', 'FusionMethod.majorityVote',
    'FusionMethod.qualityWeighted', 'expectedClassNames')
assert 'TfLiteType.float32' not in classifier
requires('lib/services/image_pipeline.dart', 'qualityMeasurementWidth = 768',
         'channelClipFraction', 'saturationClipFraction',
         'darkFraction', 'brightFraction', 'laplacianVariance')
requires('lib/services/quality_policy.dart', 'allowsStrictRejection',
         'validationCount >= 60', 'minLaplacianVariance')
requires('lib/services/acquisition_guard.dart', 'class AcquisitionGuard',
         'class AcquisitionInterrupted', 'Future.any')
requires('lib/services/experiment_log.dart', 'coffee_class_v206_experiment.json',
         'coffee_class_v205_experiment.json',
         'coffee_class_v204_experiment.json',
         'coffee_class_v203_experiment.json', 'coffee_class_v202_experiment.json',
         'coffee_class_v201_experiment.json',
         'coffee_class_v2_experiment.json', 'coffee_class_v2_device_id',
         'Random.secure()', '_writeAtomically', 'await _readEntries(source)')
requires('lib/services/native_camera2.dart', "'initialize'", "'prepare'",
         "'capture'", "'release'")
requires('android/app/src/main/kotlin/com/example/coffe_class/CoffeeCamera2.kt',
         'CONTROL_AF_STATE', 'CONTROL_AE_STATE', 'SENSOR_TIMESTAMP',
         'SENSOR_EXPOSURE_TIME', 'camera2_converged',
         'camera2_timeout_fixed_delay_fallback', 'foregroundRequested',
         'openingGeneration != sessionGeneration',
         'Camera initialization was cancelled')
requires('android/app/src/main/kotlin/com/example/coffe_class/MainActivity.kt',
         'registerViewFactory', 'onPermissionsResult')
requires('evaluation/evaluate_phone_logs.py', "event.get('device_id')",
         "parser.add_argument('--device-ids'", "event.get('fusion') is None",
         'failed/incomplete acquisitions', 'Duplicate sample ID per device')
for filename in ['build_apk.sh', 'build_apk.ps1']:
    requires(filename, 'flutter analyze', 'flutter test',
             'test_*.py', 'tools/audit_v206_source.py' if filename.endswith('.sh')
             else 'tools\\audit_v206_source.py')
assert (ROOT / 'tools/calibrate_quality_policy.py').exists()
for filename in ['test/experiment_log_test.dart',
                 'test/acquisition_guard_test.dart',
                 'evaluation/test_evaluate_phone_logs.py']:
    assert (ROOT / filename).exists()
print('PASS: v2.0.6 structural/regression audit')
print('LIMITATION: Does NOT establish Flutter/Kotlin compilation or on-device performance.')
