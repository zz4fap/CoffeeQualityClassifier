import 'dart:async';
import 'dart:io';

import 'package:camera/camera.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

import 'colorchecker_screen.dart';
import 'services/acquisition_guard.dart';
import 'services/camera_calibration.dart';
import 'services/classifier_service.dart';
import 'services/color_calibration.dart';
import 'services/experiment_log.dart';
import 'services/image_pipeline.dart';
import 'services/native_camera2.dart';
import 'services/quality_policy.dart';

List<CameraDescription> availablePhoneCameras = <CameraDescription>[];

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  if (!Platform.isAndroid) {
    try {
      availablePhoneCameras = await availableCameras();
    } catch (e) {
      debugPrint('Camera discovery failed: $e');
    }
  }
  runApp(const CoffeeClassApp());
}

class CoffeeClassApp extends StatelessWidget {
  const CoffeeClassApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'CoffeeClass v2.0.6',
    theme: ThemeData(
      colorScheme: ColorScheme.fromSeed(seedColor: const Color(0xFF376547)),
      useMaterial3: true,
    ),
    debugShowCheckedModeBanner: false,
    home: const CoffeeClassScreen(),
  );
}

class CoffeeClassScreen extends StatefulWidget {
  const CoffeeClassScreen({super.key});
  @override
  State<CoffeeClassScreen> createState() => _CoffeeClassScreenState();
}

class _CoffeeClassScreenState extends State<CoffeeClassScreen>
    with WidgetsBindingObserver {
  final ClassifierService _classifier = ClassifierService();
  final NativeCamera2 _native = NativeCamera2();
  final TextEditingController _sampleId = TextEditingController();
  CameraController? _iosCamera;
  QualityPolicy? _qualityPolicy;
  Map<String, dynamic> _cameraInfo = <String, dynamic>{};
  List<XFile> _photos = <XFile>[];
  List<FrameInference> _frames = <FrameInference>[];
  ExperimentLog? _experimentLog;
  AcquisitionGuard? _captureGuard;
  CalibrationStore? _calibrationStore;
  CameraCalibration? _calibration;
  CalibrationProfile? _validatedProfile;
  String? _calibrationCameraId;
  CalibrationType _calibrationType = CalibrationType.luminance;
  CalibrationType? _resultCalibrationType;
  bool _collectCalibration = false;
  bool _useCalibration = false;
  bool _savingCalibration = false;
  int? _knownLabel;

  bool get _controlsLocked => _busy || _exporting || _savingCalibration;
  bool _foreground = true;
  bool _nativeViewAttached = false;
  int _nativeCameraGeneration = 0;
  Future<void> _nativeOpenChain = Future<void>.value();
  Future<void> _nativeReleaseTask = Future<void>.value();
  List<Map<String, Object?>> _attemptLog = <Map<String, Object?>>[];
  bool _enhancedEnabled = false;
  bool _comparing = false;
  int? _lastEntryIndex;
  FusionMethod _fusion = FusionMethod.uniform;
  bool _modelReady = false;
  bool _cameraReady = false;
  bool _busy = false;
  bool _exporting = false;
  static const _exportChannel = MethodChannel('coffee/log_export');
  bool _strictRejection = false; // NOT available with unvalidated thresholds.
  int _maxRetakes = 0; // 0, 1, or 2, controlled by the operator.
  String _status = 'Inicializando...';
  String _logPath = '';
  String _captureFailure = '';
  int _discarded = 0;
  Map<String, dynamic> _readiness = <String, dynamic>{};

  static const Duration fallbackSettle = Duration(milliseconds: 1800);
  static const Duration minInterCapture = Duration(milliseconds: 2000);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _initialize();
  }

  Future<void> _initialize() async {
    try {
      final directory = await getApplicationDocumentsDirectory();
      final log = await ExperimentLog.open(directory);
      final policy = await QualityPolicy.fromAsset();
      await _classifier.loadModel();
      CalibrationStore? calibrationStore;
      if (Platform.isAndroid) {
        try {
          calibrationStore = await CalibrationStore.open(
            directory,
            ClassifierService.modelSha256,
          );
        } catch (error) {
          debugPrint('Calibration history unavailable: $error');
        }
      }
      if (!mounted) {
        _classifier.dispose();
        return;
      }
      setState(() {
        _experimentLog = log;
        _calibrationStore = calibrationStore;
        _qualityPolicy = policy;
        _logPath = log.file.path;
        _modelReady = true;
        _status = 'Abrindo camera...';
      });
      if (!Platform.isAndroid && _foreground) {
        await _initializeFallbackCamera();
      }
    } catch (e) {
      if (mounted) setState(() => _status = 'Erro na inicializacao: $e');
    }
  }

  /// Camera2 uses ONE session for preview, AF/AE metadata and JPEG capture.
  /// Re-opening is serialized; release on pause is deliberately NOT queued
  /// behind an in-flight initialize/prepare/capture operation.
  void _onNativeViewCreated(int id) {
    _nativeViewAttached = true;
    if (_modelReady && _foreground) _scheduleNativeOpen();
  }

  bool _canOpenNative(int generation) =>
      mounted &&
      _foreground &&
      _modelReady &&
      _nativeViewAttached &&
      generation == _nativeCameraGeneration;

  void _scheduleNativeOpen() {
    final generation = ++_nativeCameraGeneration;
    _nativeOpenChain = _nativeOpenChain
        .catchError((Object e, StackTrace st) {
          debugPrint('Previous Camera2 open error: $e');
        })
        .then((_) async {
          await _nativeReleaseTask;
          if (!_canOpenNative(generation)) return;
          try {
            final info = await _native.initialize().timeout(
              const Duration(seconds: 12),
            );
            if (!_canOpenNative(generation)) {
              // A pause has already scheduled a corresponding release. Do not
              // close a newer session from a stale initialization callback.
              return;
            }
            setState(() {
              _cameraInfo = info;
              _cameraReady = true;
              _status = 'Camera2 pronta - centralize o lote na moldura';
              _loadCalibrationForCamera(info['camera_id'] as String?);
            });
          } catch (e) {
            if (_canOpenNative(generation)) {
              setState(() {
                _cameraReady = false;
                _status = 'Camera2 indisponivel: $e';
              });
            }
          }
        });
  }

  void _scheduleNativeRelease() {
    ++_nativeCameraGeneration;
    _cameraReady = false;
    // Invoke release immediately, so a pending prepare/capture is cancelled
    // by Kotlin's releaseCamera(), rather than waiting for its 8-s timeout.
    _nativeReleaseTask = _native
        .release()
        .timeout(const Duration(seconds: 6))
        .then<void>((_) {})
        .catchError((Object e, StackTrace st) {
          debugPrint('Camera2 release error: $e');
        });
    unawaited(_nativeReleaseTask);
  }

  Future<void> _initializeFallbackCamera() async {
    if (availablePhoneCameras.isEmpty) {
      if (mounted) setState(() => _status = 'Nenhuma camera disponivel');
      return;
    }
    final old = _iosCamera;
    _iosCamera = null;
    _cameraReady = false;
    if (old != null) await old.dispose();
    final description = availablePhoneCameras.firstWhere(
      (c) => c.lensDirection == CameraLensDirection.back,
      orElse: () => availablePhoneCameras.first,
    );
    for (final preset in <ResolutionPreset>[
      ResolutionPreset.veryHigh,
      ResolutionPreset.high,
    ]) {
      final candidate = CameraController(
        description,
        preset,
        enableAudio: false,
      );
      try {
        await candidate.initialize();
        try {
          await candidate.setFlashMode(FlashMode.off);
          await candidate.setFocusPoint(const Offset(.5, .5));
          await candidate.setExposurePoint(const Offset(.5, .5));
        } catch (_) {}
        if (!mounted || !_foreground) {
          await candidate.dispose();
          return;
        }
        setState(() {
          _iosCamera = candidate;
          _cameraReady = true;
          _cameraInfo = <String, dynamic>{
            'backend': 'flutter_camera_non_android',
            'camera_name': description.name,
            'requested_resolution': preset.name,
            'real_af_ae_metadata_available': false,
          };
          _status = 'Camera pronta (sem telemetria Camera2)';
        });
        return;
      } catch (e) {
        debugPrint('Camera preset $preset failed: $e');
        await candidate.dispose();
      }
    }
    if (mounted) setState(() => _status = 'Camera indisponivel');
  }

  Future<Map<String, dynamic>> _prepareCamera() async {
    if (Platform.isAndroid) return _native.prepare();
    final camera = _iosCamera!;
    try {
      await camera.setFocusMode(FocusMode.auto);
      await camera.setExposureMode(ExposureMode.auto);
    } catch (_) {}
    await Future<void>.delayed(fallbackSettle);
    var focusLock = false, exposureLock = false;
    try {
      await camera.setFocusMode(FocusMode.locked);
      focusLock = true;
    } catch (_) {}
    try {
      await camera.setExposureMode(ExposureMode.locked);
      exposureLock = true;
    } catch (_) {}
    return <String, dynamic>{
      'readiness_source': 'fixed_delay_no_camera2_metadata',
      'af_ae_converged': false,
      'fallback_used': true,
      'fallback_reason': 'platform_does_not_expose_camera2_capture_results',
      'wait_elapsed_ms': fallbackSettle.inMilliseconds,
      'af_lock_requested': focusLock,
      'ae_lock_requested': exposureLock,
    };
  }

  Future<void> _unlockFallbackCamera() async {
    final camera = _iosCamera;
    if (camera == null) return;
    try {
      await camera.setExposureMode(ExposureMode.auto);
    } catch (_) {}
    try {
      await camera.setFocusMode(FocusMode.auto);
    } catch (_) {}
  }

  Future<void> _deleteOldPhotos() async {
    for (final photo in _photos) {
      try {
        await File(photo.path).delete();
      } catch (_) {}
    }
    _photos = <XFile>[];
  }

  void _loadCalibrationForCamera(String? cameraId) {
    if (cameraId != _calibrationCameraId) {
      _useCalibration = false;
      _collectCalibration = false;
      _knownLabel = null;
    }
    _calibrationCameraId = cameraId;
    try {
      _calibration = cameraId == null
          ? null
          : _calibrationStore?.session(cameraId, _calibrationType);
      _validatedProfile = cameraId == null
          ? null
          : _calibrationStore?.profile(cameraId, _calibrationType);
    } catch (error) {
      _calibration = null;
      _validatedProfile = null;
      debugPrint('Calibration data unavailable for camera $cameraId: $error');
    }
  }

  Future<void> _saveCalibration(CameraCalibration? next) async {
    final cameraId = _calibrationCameraId;
    final store = _calibrationStore;
    if (cameraId == null || store == null) {
      throw StateError('Câmera indisponível');
    }
    final type = _calibrationType;
    await store.save(cameraId, next, type: type);
    if (mounted &&
        cameraId == _calibrationCameraId &&
        type == _calibrationType) {
      setState(() {
        _calibration = next ?? CameraCalibration(type: type);
        _validatedProfile = store.profile(cameraId, type);
        if (_validatedProfile == null) _useCalibration = false;
      });
    }
  }

  Future<void> _changeCalibration(CameraCalibration? next) async {
    if (_controlsLocked) return;
    setState(() => _savingCalibration = true);
    try {
      await _saveCalibration(next);
      if (mounted) {
        setState(() {
          _knownLabel = null;
          _status = next == null
              ? 'Calibração reiniciada.'
              : next.finishedAt != null
              ? 'Validação concluída.'
              : 'Ajuste congelado. Use novos lotes para validar.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() => _status = 'Falha ao gravar calibração: $error');
      }
    } finally {
      if (mounted) setState(() => _savingCalibration = false);
    }
  }

  Future<void> _confirmCalibrationReset() async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Reiniciar calibração desta câmera?'),
        content: Text(
          'O ajuste e os lotes de ${_calibrationType.label} nesta câmera serão removidos.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancelar'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Reiniciar'),
          ),
        ],
      ),
    );
    if (confirmed == true && mounted) await _changeCalibration(null);
  }

  void _selectCalibrationType(CalibrationType? type) {
    if (type == null || type == _calibrationType || _controlsLocked) return;
    setState(() {
      _calibrationType = type;
      _knownLabel = null;
      _useCalibration = false;
      _loadCalibrationForCamera(_calibrationCameraId);
    });
  }

  Future<void> _openChart({required bool fromCamera}) async {
    final session = _calibration;
    final cameraId = _calibrationCameraId;
    if (_controlsLocked ||
        !_collectCalibration ||
        !_cameraReady ||
        cameraId == null ||
        session == null ||
        session.isFitting ||
        session.hasAdjustment) {
      return;
    }
    final guard = fromCamera ? AcquisitionGuard() : null;
    _captureGuard = guard;
    setState(() {
      _busy = true;
      _status = fromCamera
          ? 'Fotografando o ColorChecker...'
          : 'Abrindo foto do cartão...';
    });
    XFile? file;
    try {
      if (guard != null) {
        await guard.wait(_native.prepare());
        final photo = await _takeNativePhoto(guard);
        file = photo.file;
      } else {
        file = await ImagePicker().pickImage(
          source: ImageSource.gallery,
          maxWidth: 2400,
          maxHeight: 2400,
          requestFullMetadata: false,
        );
      }
      if (!mounted) return;
      if (file == null) {
        setState(() => _status = 'Seleção de foto cancelada.');
        return;
      }
      if (await file.length() > 24 * 1024 * 1024) {
        throw const FormatException('Use uma imagem de até 24 MB.');
      }
      final bytes = await file.readAsBytes();
      guard?.check();
      if (!mounted) return;
      _captureGuard = null;
      final correction = await Navigator.of(context).push<ChartCorrection>(
        MaterialPageRoute(
          builder: (_) => ColorCheckerScreen(bytes: bytes, type: session.type),
        ),
      );
      if (!mounted) return;
      if (correction == null) {
        setState(() => _status = 'Medição do cartão cancelada.');
        return;
      }
      if (_calibrationCameraId != cameraId ||
          _calibrationType != session.type) {
        throw StateError('A câmera ou o tipo de calibração mudou.');
      }
      await _saveCalibration(
        CameraCalibration(type: session.type, chart: correction),
      );
      if (mounted) {
        setState(() {
          _status =
              'Ajuste do cartão congelado. Registre os lotes de validação.';
          _knownLabel = null;
        });
      }
    } on AcquisitionInterrupted {
      if (mounted) {
        setState(
          () => _status =
              'Foto do cartão cancelada: aplicativo em segundo plano.',
        );
      }
    } catch (error) {
      if (mounted) setState(() => _status = 'Falha ao abrir cartão: $error');
    } finally {
      if (fromCamera && file != null) await _deletePhoto(file);
      if (identical(_captureGuard, guard)) _captureGuard = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<List<Scores>> _scoreCalibrationFrame(
    FrameInference frame,
    CameraCalibration session,
    AcquisitionGuard guard,
  ) async {
    final chart = session.chart;
    if (chart != null) {
      final baseline = frame.baseline;
      final enhanced = await guard.wait(
        _classifier.predictStrength(frame, ImagePipeline.correctionStrength),
      );
      final calibrated = await guard.wait(
        _classifier.predictChart(frame, chart),
      );
      return [baseline, enhanced.$1, calibrated.$1];
    }
    final candidate = session.candidate;
    final strengths = candidate == null
        ? calibrationStrengths
        : [
            0.0,
            ImagePipeline.correctionStrength,
            calibrationStrengths[candidate],
          ];
    final byStrength = <double, Scores>{};
    for (final strength in strengths.toSet()) {
      guard.check();
      final result = await guard.wait(
        _classifier.predictStrength(frame, strength),
      );
      byStrength[strength] = result.$1;
    }
    return strengths.map((strength) => byStrength[strength]!).toList();
  }

  Future<NativePhoto> _takeNativePhoto(AcquisitionGuard guard) async {
    try {
      return await guard.wait(
        _native.takePicture(),
        onLateValue: (photo) => unawaited(_deletePhoto(photo.file)),
      );
    } on PlatformException catch (error) {
      if (mounted &&
          _foreground &&
          !guard.isCancelled &&
          (error.code == 'capture_timeout' ||
              error.code == 'capture_buffer_lost' ||
              error.code == 'capture_aborted' ||
              error.code == 'capture_failed' ||
              error.code == 'jpeg_read_failed')) {
        // A pending JPEG from this failed request belongs to the old session.
        _scheduleNativeRelease();
        _scheduleNativeOpen();
      }
      rethrow;
    }
  }

  Future<void> _capture() async {
    final policy = _qualityPolicy;
    final log = _experimentLog;
    if (_controlsLocked ||
        !_foreground ||
        !_modelReady ||
        !_cameraReady ||
        policy == null ||
        log == null ||
        (!Platform.isAndroid && _iosCamera?.value.isInitialized != true)) {
      return;
    }
    final sampleId = _sampleId.text.trim();
    if (sampleId.isEmpty) {
      setState(() => _status = 'Informe o ID da amostra antes da captura.');
      return;
    }
    final calibration = _collectCalibration ? _calibration : null;
    final knownLabel = _knownLabel;
    final lotId = normalizeLotId(sampleId);
    if (_collectCalibration) {
      if (calibration == null || !calibration.canRegister) return;
      if (knownLabel == null || calibration.contains(lotId)) {
        setState(
          () => _status = knownLabel == null
              ? 'Selecione a classe conhecida do lote antes de capturar.'
              : 'Este ID de lote já foi usado nesta calibração.',
        );
        return;
      }
    }
    final profile = calibration == null && _useCalibration
        ? _validatedProfile
        : null;
    final maxRetakes = calibration == null ? _maxRetakes : 0;
    final cameraId = _calibrationCameraId;
    FocusScope.of(context).unfocus();
    final guard = AcquisitionGuard();
    final runEnhanced = calibration == null && _enhancedEnabled;
    _captureGuard = guard;
    setState(() {
      _busy = true;
      _captureFailure = '';
      _lastEntryIndex = null;
      _resultCalibrationType = profile?.type;
      _frames = <FrameInference>[];
      _attemptLog = <Map<String, Object?>>[];
      _discarded = 0;
      _status = 'Aguardando foco/exposicao Camera2...';
    });
    final initialTime = DateTime.now().toUtc();
    final acceptedPhotos = <XFile>[];
    final createdPhotos = <XFile>[];
    final analyses = <FrameInference>[];
    final clock = Stopwatch()..start();
    int? lastRequestStartMs;
    int? lastSensorTimestampNs;
    try {
      await guard.wait(_deleteOldPhotos());
      _readiness = await guard.wait(_prepareCamera());
      guard.check();
      final fallback = _readiness['fallback_used'] == true;
      if (fallback) {
        setState(
          () =>
              _status = 'Camera sem convergencia confirmada - usando fallback',
        );
      }
      var failed = false;
      for (var i = 0; i < 3 && !failed; i++) {
        var accepted = false;
        for (var retry = 0; retry <= maxRetakes; retry++) {
          if (!mounted) {
            failed = true;
            break;
          }
          if (lastRequestStartMs != null) {
            final remaining =
                minInterCapture.inMilliseconds -
                (clock.elapsedMilliseconds - lastRequestStartMs);
            if (remaining > 0) {
              await guard.wait(
                Future<void>.delayed(Duration(milliseconds: remaining)),
              );
            }
          }
          guard.check();
          setState(
            () => _status =
                'Foto ${i + 1}/3, tentativa ${retry + 1}/${maxRetakes + 1}',
          );
          final requestUtc = DateTime.now().toUtc();
          final startMs = clock.elapsedMilliseconds;
          final actualInterRequestMs = lastRequestStartMs == null
              ? null
              : startMs - lastRequestStartMs;
          lastRequestStartMs = startMs;
          XFile photo;
          Map<String, dynamic> captureMetadata;
          if (Platform.isAndroid) {
            final nativePhoto = await _takeNativePhoto(guard);
            photo = nativePhoto.file;
            captureMetadata = nativePhoto.metadata;
          } else {
            photo = await guard.wait(
              _iosCamera!.takePicture(),
              onLateValue: (orphanedPhoto) {
                unawaited(_deletePhoto(orphanedPhoto));
              },
            );
            captureMetadata = <String, dynamic>{
              'timestamp_provenance': 'flutter_request_time_only',
              'sensor_timestamp_ns': null,
            };
          }
          createdPhotos.add(photo);
          final sensorTimestamp =
              (captureMetadata['sensor_timestamp_ns'] as num?)?.toInt();
          final actualSensorIntervalMs =
              sensorTimestamp != null && lastSensorTimestampNs != null
              ? (sensorTimestamp - lastSensorTimestampNs) / 1000000.0
              : null;
          if (sensorTimestamp != null) lastSensorTimestampNs = sensorTimestamp;
          final intervalViolation =
              actualSensorIntervalMs != null && actualSensorIntervalMs < 1800;
          final inference = await guard.wait(
            _classifier.analyzeImage(
              photo,
              runEnhanced: runEnhanced,
              calibrationStrength: profile?.strength,
              chart: profile?.chart,
            ),
          );
          final issues = inference.quality.evaluate(policy);
          if (intervalViolation) {
            issues.add('physical_shutter_interval_below_1800ms');
          }
          final poor = issues.isNotEmpty;
          final retake = poor && retry < maxRetakes;
          final finalReject =
              intervalViolation ||
              (calibration == null &&
                  poor &&
                  _strictRejection &&
                  policy.allowsStrictRejection);
          final acceptedThisAttempt = !retake && !finalReject;
          _attemptLog.add(<String, Object?>{
            'frame_index': i + 1,
            'attempt_number': retry + 1,
            'requested_at_utc': requestUtc.toIso8601String(),
            'capture_completed_utc': DateTime.now().toUtc().toIso8601String(),
            'monotonic_start_ms': startMs,
            'observed_inter_request_interval_ms': actualInterRequestMs,
            'observed_sensor_exposure_interval_ms': actualSensorIntervalMs,
            'sensor_interval_below_1800ms': intervalViolation,
            'minimum_inter_request_interval_ms': minInterCapture.inMilliseconds,
            'capture_metadata': captureMetadata,
            'quality': inference.quality.toJson(),
            'policy_warnings': issues,
            'rejected': !acceptedThisAttempt,
            'rejection_reason': finalReject
                ? (intervalViolation
                      ? 'insufficient_sensor_capture_interval'
                      : 'quality_gate_exhausted')
                : (retake ? 'retake_due_to_quality' : null),
            'accepted_with_quality_warning': acceptedThisAttempt && poor,
            'result': acceptedThisAttempt
                ? 'accepted'
                : (finalReject ? 'failed_quality_gate' : 'retake'),
          });
          if (retake || finalReject) {
            _discarded++;
            try {
              await File(photo.path).delete();
            } catch (_) {}
            if (finalReject) {
              _captureFailure =
                  '${intervalViolation ? 'Intervalo real entre exposicoes insuficiente' : 'Qualidade insuficiente'} apos ${retry + 1} tentativa(s) na foto ${i + 1}. '
                  'Corrija iluminacao/foco e repita a aquisicao.';
              failed = true;
              break;
            }
          } else {
            acceptedPhotos.add(photo);
            analyses.add(inference);
            accepted = true;
            break;
          }
        }
        if (!accepted) failed = true;
      }
      _photos = acceptedPhotos;
      _frames = analyses;
      guard.check();
      _cameraInfo = Platform.isAndroid
          ? await guard.wait(_native.capabilities())
          : _cameraInfo;
      if ((calibration != null || profile != null) &&
          _cameraInfo['camera_id'] != cameraId) {
        throw StateError('A câmera mudou durante a captura');
      }
      if (calibration != null &&
          analyses.length == 3 &&
          _captureFailure.isEmpty) {
        setState(
          () => _status = 'Avaliando ajustes sobre as mesmas 3 fotos...',
        );
        final scores = <List<Scores>>[];
        for (final frame in analyses) {
          scores.add(await _scoreCalibrationFrame(frame, calibration, guard));
        }
        guard.check();
        await _saveCalibration(
          calibration.add(
            CalibrationLot(
              lotId,
              knownLabel!,
              averageCalibrationScores(scores),
            ),
          ),
        );
        if (mounted) {
          _sampleId.clear();
          _knownLabel = null;
        }
      }
      if (mounted) {
        setState(() {
          _status = _captureFailure.isNotEmpty
              ? _captureFailure
              : analyses.length == 3
              ? (calibration != null
                    ? 'Lote registrado (3 fotos).'
                    : profile != null
                    ? 'Classificação com perfil calibrado (3 fotos)'
                    : runEnhanced
                    ? 'Comparação pronta (3 fotos)'
                    : 'Baseline pronto (3 fotos)')
              : 'Falha de captura: ${analyses.length}/3 fotos';
        });
      }
    } on AcquisitionInterrupted {
      // The camera was released on backgrounding. Do not append a partial
      // capture or send its predictions to the scientific evaluator.
      _captureFailure = 'Captura cancelada: aplicativo em segundo plano.';
      _attemptLog = <Map<String, Object?>>[];
      _readiness = <String, dynamic>{};
      for (final photo in createdPhotos) {
        await _deletePhoto(photo);
      }
      acceptedPhotos.clear();
      _photos = <XFile>[];
      _frames = <FrameInference>[];
      _discarded = 0;
      if (mounted) setState(() => _status = _captureFailure);
    } catch (e) {
      if (!guard.isCancelled) {
        for (final photo in createdPhotos) {
          await _deletePhoto(photo);
        }
        _photos = <XFile>[];
        _frames = <FrameInference>[];
        _captureFailure = 'Erro de aquisicao: $e';
        if (mounted) setState(() => _status = _captureFailure);
      }
    } finally {
      if (!Platform.isAndroid && _foreground) {
        await _unlockFallbackCamera();
      }
      if (!guard.isCancelled && calibration == null) {
        await _writeExperimentEntry(
          initialTime,
          sampleId,
          runEnhanced: runEnhanced,
          profile: profile,
        );
      }
      if (identical(_captureGuard, guard)) _captureGuard = null;
      if (mounted) setState(() => _busy = false);
    }
  }

  static Future<void> _deletePhoto(XFile photo) async {
    try {
      await File(photo.path).delete();
    } catch (_) {}
  }

  static Map<String, Object?> _fusionResults(List<FrameInference> frames) =>
      <String, Object?>{
        for (final profile in ProcessingProfile.values)
          if (frames.isNotEmpty &&
              frames.every((frame) => frame.probabilities(profile) != null))
            profile.name: <String, Object?>{
              for (final strategy in FusionMethod.values)
                strategy.name: ClassifierService.fuse(
                  frames,
                  profile,
                  strategy,
                )?.toJson(),
            },
      };

  Future<void> _setEnhanced(bool enabled) async {
    if (_busy || _exporting) return;
    final hasTriplet = _frames.length == 3 && _captureFailure.isEmpty;
    if (!enabled ||
        !hasTriplet ||
        _frames.every((frame) => frame.enhanced != null)) {
      setState(() {
        _enhancedEnabled = enabled;
        if (hasTriplet) {
          _status = enabled
              ? 'Comparação pronta (mesmas 3 fotos)'
              : 'Baseline pronto (3 fotos)';
        }
      });
      return;
    }
    final log = _experimentLog;
    final index = _lastEntryIndex;
    if (log == null || index == null) {
      setState(
        () => _status = 'Histórico indisponível. Faça uma nova captura.',
      );
      return;
    }
    final guard = AcquisitionGuard();
    _captureGuard = guard;
    setState(() {
      _enhancedEnabled = true;
      _busy = true;
      _comparing = true;
      _status = 'Aplicando Enhanced às mesmas fotos...';
    });
    try {
      final results = <FrameInference>[];
      for (final frame in _frames) {
        guard.check();
        results.add(await guard.wait(_classifier.addEnhanced(frame)));
      }
      guard.check();
      await log.addComparison(
        index,
        frames: results.map((frame) => frame.toJson()).toList(),
        fusion: _fusionResults(results),
      );
      if (!mounted) return;
      setState(() {
        _frames = results;
        _status = 'Comparação pronta (mesmas 3 fotos)';
      });
    } on AcquisitionInterrupted {
      if (mounted) {
        setState(() {
          _enhancedEnabled = false;
          _status = 'Comparação interrompida. Ative o Enhanced novamente.';
        });
      }
    } catch (error) {
      if (mounted) {
        setState(() {
          _enhancedEnabled = false;
          _status = 'Não foi possível comparar: $error';
        });
      }
    } finally {
      _captureGuard = null;
      if (mounted) {
        setState(() {
          _busy = false;
          _comparing = false;
        });
      }
    }
  }

  Future<void> _writeExperimentEntry(
    DateTime timestamp,
    String sampleId, {
    required bool runEnhanced,
    CalibrationProfile? profile,
  }) async {
    final policy = _qualityPolicy;
    final entry = <String, Object?>{
      'schema': 'coffee_acquisition_v206',
      'event_type': 'acquisition',
      'version': '2.0.6',
      'model_sha256': ClassifierService.modelSha256,
      'class_order': ClassifierService.expectedClassNames,
      'timestamp_utc': timestamp.toIso8601String(),
      'sample_id': sampleId,
      'device_platform': Platform.operatingSystem,
      'device_id': _experimentLog?.deviceId,
      'camera': _cameraInfo,
      'readiness': _readiness,
      'quality_policy': policy?.toJson(),
      'thresholds_externally_validated': policy?.allowsStrictRejection ?? false,
      'strict_rejection_enabled': _strictRejection,
      'max_retakes_per_frame': _maxRetakes,
      'discarded_frames': _discarded,
      'captured_frame_count': _frames.length,
      'valid_triplet': _frames.length == 3 && _captureFailure.isEmpty,
      'failure_reason': _captureFailure.isEmpty ? null : _captureFailure,
      'attempts': _attemptLog,
      'preprocessing_profiles': <String>[
        'baseline',
        if (runEnhanced) 'enhanced',
        if (profile != null) 'calibrated',
      ],
      if (profile != null) 'calibration_profile': profile.toJson(),
      'enhanced_execution': runEnhanced ? 'during_capture' : 'disabled',
      'frames': _frames.map((f) => f.toJson()).toList(),
      // Report no fused result for partial or failed three-image acquisitions.
      'fusion': _frames.length == 3 && _captureFailure.isEmpty
          ? _fusionResults(_frames)
          : null,
    };
    try {
      final log = _experimentLog;
      if (log == null) throw StateError('Experiment log not loaded');
      _lastEntryIndex = await log.append(entry);
      if (mounted) setState(() => _logPath = log.file.path);
    } catch (e) {
      debugPrint('Log file write failed: $e');
      if (mounted) setState(() => _status = 'Falha ao gravar JSON: $e');
    }
  }

  Future<void> _exportLog() async {
    final log = _experimentLog;
    if (log == null || log.isEmpty || _busy || _exporting) return;
    setState(() => _exporting = true);
    try {
      final String message;
      if (Platform.isAndroid) {
        final saved = await _exportChannel.invokeMethod<bool>(
          'saveJson',
          <String, String>{'path': log.file.path},
        );
        if (saved != true) return;
        message = 'Histórico JSON salvo';
      } else {
        await Clipboard.setData(ClipboardData(text: log.export()));
        message = 'Log JSON copiado';
      }
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    } catch (error) {
      debugPrint('Log export failed: $error');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Não foi possível exportar o histórico. Tente novamente.',
            ),
          ),
        );
      }
    } finally {
      if (mounted) setState(() => _exporting = false);
    }
  }

  Widget _resultCard(ProcessingProfile profile) {
    final decision = _frames.length == 3 && _captureFailure.isEmpty
        ? ClassifierService.fuse(_frames, profile, _fusion)
        : null;
    return Card(
      elevation: profile == ProcessingProfile.baseline ? 3 : 0,
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          children: <Widget>[
            Text(switch (profile) {
              ProcessingProfile.baseline => 'BASELINE: original',
              ProcessingProfile.enhanced => 'ENHANCED: iluminacao limitada',
              ProcessingProfile.calibrated =>
                'CALIBRADO · ${(_resultCalibrationType ?? CalibrationType.luminance).label}',
            }, style: const TextStyle(fontWeight: FontWeight.bold)),
            if (decision != null) ...<Widget>[
              const SizedBox(height: 6),
              Text(
                decision.label,
                style: const TextStyle(
                  fontSize: 24,
                  fontWeight: FontWeight.bold,
                ),
              ),
              Text(
                '${(100 * decision.probability).toStringAsFixed(1)}% '
                '(score nao calibrado)',
              ),
            ] else
              const Text('Sem classificacao: trinca de 3 fotos necessaria'),
          ],
        ),
      ),
    );
  }

  Widget _calibrationControls(CameraCalibration session) {
    final labels = ClassifierService.expectedClassNames;
    if (!session.isFitting && !session.hasAdjustment) {
      return Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          const Text(
            'Use um ColorChecker Classic de 24 quadrados sob a mesma iluminação '
            'dos grãos. Enquadre o painel com margem e evite reflexos.',
          ),
          OutlinedButton.icon(
            onPressed: _controlsLocked || !_cameraReady
                ? null
                : () => _openChart(fromCamera: true),
            icon: const Icon(Icons.camera_alt_outlined),
            label: const Text('Fotografar ColorChecker'),
          ),
          TextButton(
            onPressed: _controlsLocked || !_cameraReady
                ? null
                : () => _openChart(fromCamera: false),
            child: const Text('Abrir foto do ColorChecker'),
          ),
        ],
      );
    }
    final fitting = session.isFitting;
    final counts = session.counts(fitting ? session.fit : session.validation);
    final report = session.report;
    String percent(double value) => '${(100 * value).toStringAsFixed(1)}%';
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          fitting
              ? 'Ajuste do pré-processamento'
              : 'Validação com lotes independentes',
          style: const TextStyle(fontWeight: FontWeight.bold),
        ),
        Text(
          fitting
              ? 'Use lotes distintos, com classe já confirmada. São necessárias 3 fotos automáticas por lote.'
              : session.chart != null
              ? 'Use ao menos cinco lotes por classe com classificação confirmada. '
                    'Mantenha a iluminação do cartão durante a validação.'
              : 'Use lotes físicos diferentes dos usados no ajuste. O ajuste está congelado.',
        ),
        if (session.chart case final chart?)
          Text('Iluminação do ajuste: ${chart.light}'),
        Text(
          [
            for (var i = 0; i < labels.length; i++)
              '${labels[i]} ${counts[i]}/$minimumLotsPerClass',
          ].join('  •  '),
        ),
        if (report == null)
          DropdownButton<int>(
            isExpanded: true,
            value: _knownLabel,
            hint: const Text('Classe conhecida do lote'),
            items: [
              for (var i = 0; i < labels.length; i++)
                DropdownMenuItem(value: i, child: Text(labels[i])),
            ],
            onChanged: _controlsLocked
                ? null
                : (value) => setState(() => _knownLabel = value),
          ),
        if (fitting)
          OutlinedButton(
            onPressed: !_controlsLocked && session.canFreeze
                ? () => _changeCalibration(session.freeze())
                : null,
            child: const Text('Congelar ajuste e iniciar validação'),
          )
        else if (report == null)
          OutlinedButton(
            onPressed: !_controlsLocked && session.canFinish
                ? () => _changeCalibration(session.finish())
                : null,
            child: const Text('Concluir validação'),
          ),
        if (report != null) ...[
          Text(
            report.approved
                ? 'Perfil aprovado para esta câmera.'
                : 'Validação inconclusiva ou inferior. Perfil indisponível para uso.',
          ),
          for (final (name, metrics) in [
            ('Baseline', report.baseline),
            ('Enhanced', report.enhanced),
            ('Ajuste testado', report.calibrated),
          ])
            Text(
              '$name · F1 macro ${percent(metrics.macroF1)} · '
              'acurácia ${percent(metrics.accuracy)}\n'
              '${[for (var i = 0; i < labels.length; i++) '${labels[i]} ${percent(metrics.recall[i])}'].join('  •  ')}',
            ),
        ],
        if (session.fit.isNotEmpty || session.chart != null)
          TextButton(
            onPressed: _controlsLocked ? null : _confirmCalibrationReset,
            child: const Text('Reiniciar calibração'),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final policy = _qualityPolicy;
    final previewReady =
        _cameraReady &&
        (Platform.isAndroid || _iosCamera?.value.isInitialized == true);
    final warnings = _frames
        .where((f) => policy != null && f.quality.evaluate(policy).isNotEmpty)
        .length;
    return Scaffold(
      appBar: AppBar(title: const Text('CoffeeClass v2.0.6')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: <Widget>[
            const Text(
              'Classifique no Baseline e ative o Enhanced para comparar as mesmas fotos.',
            ),
            if (_experimentLog != null)
              SelectableText(
                'device_id anonimo: ${_experimentLog!.deviceId}; '
                'registros preservados: ${_experimentLog!.length}',
                style: const TextStyle(fontSize: 11),
              ),
            const SizedBox(height: 8),
            TextField(
              controller: _sampleId,
              enabled: !_controlsLocked,
              decoration: const InputDecoration(
                labelText: 'ID da amostra (mesmo ID entre aparelhos)',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 285,
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: ColoredBox(
                  color: Colors.black,
                  child: Platform.isAndroid
                      ? (_modelReady
                            ? AndroidView(
                                viewType: 'coffee/camera2_preview',
                                onPlatformViewCreated: _onNativeViewCreated,
                              )
                            : const Center(child: CircularProgressIndicator()))
                      : (previewReady && _iosCamera != null
                            ? CameraPreview(_iosCamera!)
                            : const Center(child: CircularProgressIndicator())),
                ),
              ),
            ),
            const SizedBox(height: 6),
            const Text(
              'Centralize os graos; mantenha iluminacao difusa e fundo constante.',
            ),
            const SizedBox(height: 8),
            Text(
              'Captura: ${minInterCapture.inMilliseconds} ms MINIMOS entre solicitacoes; '
              'Camera2 AF/AE quando disponivel. Fallback identificado no JSON.',
            ),
            const SizedBox(height: 8),
            Text(
              'Politica de qualidade: ${policy?.calibrationSource ?? 'carregando'}; '
              'validacao independente: ${policy?.allowsStrictRejection == true ? 'SIM' : 'NAO'}',
            ),
            const SizedBox(height: 6),
            if (!_collectCalibration) ...[
              DropdownButton<int>(
                value: _maxRetakes,
                isExpanded: true,
                items: const <DropdownMenuItem<int>>[
                  DropdownMenuItem(
                    value: 0,
                    child: Text('Nenhuma recaptura (estudo primario)'),
                  ),
                  DropdownMenuItem(
                    value: 1,
                    child: Text('Ate 1 recaptura por foto'),
                  ),
                  DropdownMenuItem(
                    value: 2,
                    child: Text('Ate 2 recapturas por foto'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (v) => setState(() => _maxRetakes = v ?? 0),
              ),
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Rejeicao obrigatoria de fotos ruins'),
                subtitle: const Text(
                  'Disponivel somente com limites validados. Sem isso, fotografa com alertas.',
                ),
                value:
                    _strictRejection && policy?.allowsStrictRejection == true,
                onChanged: _busy || policy?.allowsStrictRejection != true
                    ? null
                    : (v) => setState(() => _strictRejection = v ?? false),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Ativar Enhanced'),
                value: _enhancedEnabled,
                onChanged: _busy || _exporting || !_modelReady
                    ? null
                    : _setEnhanced,
              ),
            ],
            if (Platform.isAndroid) ...[
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('Calibrar câmera'),
                value: _collectCalibration,
                onChanged:
                    _controlsLocked || !previewReady || _calibration == null
                    ? null
                    : (enabled) {
                        setState(() {
                          _collectCalibration = enabled;
                          _knownLabel = null;
                          _sampleId.clear();
                          _lastEntryIndex = null;
                          _frames = [];
                          _attemptLog = [];
                          _captureFailure = '';
                          _status = enabled
                              ? 'Escolha o tipo de calibração.'
                              : 'Câmera pronta.';
                        });
                      },
              ),
              if (_calibration != null) ...[
                Text(
                  _collectCalibration
                      ? 'Tipo de calibração'
                      : 'Tipo de perfil calibrado',
                ),
                DropdownButton<CalibrationType>(
                  isExpanded: true,
                  value: _calibrationType,
                  items: [
                    for (final type in CalibrationType.values)
                      DropdownMenuItem(value: type, child: Text(type.label)),
                  ],
                  onChanged: _controlsLocked ? null : _selectCalibrationType,
                ),
              ],
              if (_collectCalibration && _calibration != null)
                _calibrationControls(_calibration!)
              else if (!_collectCalibration)
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Usar perfil calibrado'),
                  subtitle: Text(
                    _validatedProfile == null
                        ? 'Requer validação nesta câmera.'
                        : _validatedProfile!.chart == null
                        ? 'Aplicado a partir da próxima captura.'
                        : 'Use sob a iluminação: ${_validatedProfile!.chart!.light}',
                  ),
                  value: _useCalibration,
                  onChanged:
                      _controlsLocked ||
                          !previewReady ||
                          _validatedProfile == null
                      ? null
                      : (enabled) => setState(() => _useCalibration = enabled),
                ),
            ],
            if (!_collectCalibration || _calibration?.canRegister == true)
              FilledButton.icon(
                onPressed: previewReady && _modelReady && !_controlsLocked
                    ? _capture
                    : null,
                icon: _busy
                    ? const SizedBox.square(
                        dimension: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Icon(Icons.camera_alt),
                label: Text(
                  _comparing
                      ? 'Comparando...'
                      : _busy
                      ? 'Capturando...'
                      : _collectCalibration
                      ? 'Registrar lote (3 fotos)'
                      : 'Classificar 3 fotos',
                ),
              ),
            const SizedBox(height: 8),
            Text(_status, textAlign: TextAlign.center),
            if (_readiness.isNotEmpty)
              Text(
                'AF/AE: ${_readiness['af_ae_converged'] == true ? 'CONVERGIU' : 'NAO CONFIRMADO'} '
                '| via ${_readiness['readiness_source']} '
                '| fallback=${_readiness['fallback_used']}',
              ),
            if (!_collectCalibration &&
                (_frames.isNotEmpty || _attemptLog.isNotEmpty)) ...<Widget>[
              const Divider(height: 28),
              Text(
                'Aceitas: ${_frames.length}/3 | alertas: $warnings | '
                'rejeitadas: $_discarded | tentativas: ${_attemptLog.length}',
              ),
              if (_captureFailure.isNotEmpty)
                Text(
                  _captureFailure,
                  style: const TextStyle(color: Colors.red),
                ),
              const SizedBox(height: 10),
              if (_frames.length == 3 && _captureFailure.isEmpty) ...[
                const Text('Método de agregação das 3 fotos'),
                DropdownButton<FusionMethod>(
                  isExpanded: true,
                  value: _fusion,
                  items: const <DropdownMenuItem<FusionMethod>>[
                    DropdownMenuItem(
                      value: FusionMethod.uniform,
                      child: Text('Média de probabilidades (padrão)'),
                    ),
                    DropdownMenuItem(
                      value: FusionMethod.majorityVote,
                      child: Text('Votação por maioria'),
                    ),
                    DropdownMenuItem(
                      value: FusionMethod.qualityWeighted,
                      child: Text('Peso pela qualidade da foto'),
                    ),
                    DropdownMenuItem(
                      value: FusionMethod.highestConfidence,
                      child: Text('Maior score individual (histórico)'),
                    ),
                    DropdownMenuItem(
                      value: FusionMethod.entropyWeighted,
                      child: Text('Peso por entropia (não calibrado)'),
                    ),
                  ],
                  onChanged: (method) {
                    if (method != null) setState(() => _fusion = method);
                  },
                ),
                if (_fusion == FusionMethod.majorityVote)
                  const Text(
                    'Cada foto tem um voto. Se houver empate, vale a média '
                    'das probabilidades.',
                  ),
                if (_fusion == FusionMethod.qualityWeighted)
                  const Text('Fotos com alertas têm metade do peso inicial.'),
              ],
              _resultCard(ProcessingProfile.baseline),
              if (_enhancedEnabled &&
                  _frames.every((frame) => frame.enhanced != null))
                _resultCard(ProcessingProfile.enhanced),
              if (_frames.isNotEmpty &&
                  _frames.every((frame) => frame.calibrated != null))
                _resultCard(ProcessingProfile.calibrated),
              const SizedBox(height: 8),
              for (var i = 0; i < _frames.length; i++)
                Text(
                  'Foto ${i + 1}: ${_frames[i].quality.width}x${_frames[i].quality.height}; '
                  'metricas ${_frames[i].quality.metricWidth}x${_frames[i].quality.metricHeight}; '
                  'Y=${_frames[i].quality.meanLuminance.toStringAsFixed(1)}, '
                  'sharpness=${_frames[i].quality.laplacianVariance.toStringAsFixed(1)}; '
                  '${_frames[i].quality.evaluate(policy!).join(', ')}',
                ),
            ],
            // Restore/export archived field results even immediately after a
            // restart, before another three-photo acquisition is performed.
            if (_experimentLog != null && !_experimentLog!.isEmpty) ...<Widget>[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: _controlsLocked ? null : _exportLog,
                icon: Icon(Platform.isAndroid ? Icons.save_alt : Icons.copy),
                label: Text(
                  Platform.isAndroid
                      ? 'Salvar histórico JSON'
                      : 'Copiar histórico JSON',
                ),
              ),
              if (_logPath.isNotEmpty)
                SelectableText(
                  'Log interno: $_logPath',
                  style: const TextStyle(fontSize: 11),
                ),
            ],
          ],
        ),
      ),
    );
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached) {
      if (!_foreground) return;
      _foreground = false;
      // Wake the capture Future immediately even if Camera2 is waiting for
      // its AF/AE or JPEG callbacks. The native release also aborts requests.
      _captureGuard?.cancel();
      if (Platform.isAndroid) {
        _scheduleNativeRelease();
      } else {
        _cameraReady = false;
        final old = _iosCamera;
        _iosCamera = null;
        if (old != null) unawaited(old.dispose());
      }
    } else if (state == AppLifecycleState.resumed && !_foreground) {
      _foreground = true;
      if (!_modelReady) return;
      if (Platform.isAndroid) {
        if (_nativeViewAttached) _scheduleNativeOpen();
      } else {
        unawaited(_initializeFallbackCamera());
      }
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _sampleId.dispose();
    _foreground = false;
    _captureGuard?.cancel();
    if (Platform.isAndroid) {
      _scheduleNativeRelease();
    }
    final ios = _iosCamera;
    if (ios != null) unawaited(ios.dispose());
    _classifier.dispose();
    for (final photo in _photos) {
      try {
        File(photo.path).deleteSync();
      } catch (_) {}
    }
    super.dispose();
  }
}
