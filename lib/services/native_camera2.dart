import 'package:camera/camera.dart';
import 'package:flutter/services.dart';

/// Android-only Camera2 bridge. This uses the same Camera2 capture session for
/// preview, AF/AE CaptureResult metadata and JPEG photographs. Never treat a
/// fixed delay or a successful lock *request* as AF/AE convergence.
class NativeCamera2 {
  static const MethodChannel _channel = MethodChannel('coffee/camera2');
  Future<Map<String, dynamic>> initialize() => _map('initialize');
  Future<Map<String, dynamic>> prepare() => _map('prepare');
  Future<Map<String, dynamic>> capabilities() => _map('capabilities');
  Future<Map<String, dynamic>> release() => _map('release');
  Future<NativePhoto> takePicture() async {
    final data = await _map('capture');
    final path = data['file_path'];
    if (path is! String || path.isEmpty) {
      throw StateError('Camera2 did not return a JPEG file');
    }
    return NativePhoto(XFile(path), data);
  }
  Future<Map<String, dynamic>> _map(String method) async {
    final value = await _channel.invokeMapMethod<String, dynamic>(method);
    if (value == null) throw StateError('Camera2 $method returned null');
    return Map<String, dynamic>.from(value);
  }
}

class NativePhoto {
  const NativePhoto(this.file, this.metadata);
  final XFile file;
  final Map<String, dynamic> metadata;
}
