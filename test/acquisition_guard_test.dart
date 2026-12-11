import 'dart:async';

import 'package:coffe_class/services/acquisition_guard.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('cancellation ends a blocked camera wait', () async {
    final pending = Completer<int>();
    final guard = AcquisitionGuard();
    final future = guard.wait(pending.future);
    guard.cancel();
    await expectLater(future, throwsA(isA<AcquisitionInterrupted>()));
    pending.complete(10);
  });

  test('successful operation is returned if not cancelled', () async {
    final guard = AcquisitionGuard();
    expect(await guard.wait(Future<int>.value(12)), 12);
  });

  test('late photo is cleaned up after lifecycle cancellation', () async {
    final pending = Completer<String>();
    final guard = AcquisitionGuard();
    String? cleaned;
    final operation = guard.wait(pending.future,
        onLateValue: (String path) => cleaned = path);
    guard.cancel();
    await expectLater(operation, throwsA(isA<AcquisitionInterrupted>()));
    pending.complete('photo.jpg');
    await Future<void>.delayed(Duration.zero);
    expect(cleaned, 'photo.jpg');
  });
}
