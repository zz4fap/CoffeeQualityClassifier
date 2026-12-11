import 'dart:async';

/// Cancellation signal for an acquisition when the application loses focus.
/// It can stop waiting for a slow camera operation without misreporting the
/// operation as a successful photo. Camera2 resources are released separately.
class AcquisitionInterrupted implements Exception {
  const AcquisitionInterrupted();
}

class AcquisitionGuard {
  final Completer<void> _cancelled = Completer<void>();

  bool get isCancelled => _cancelled.isCompleted;

  void cancel() {
    if (!_cancelled.isCompleted) _cancelled.complete();
  }

  void check() {
    if (isCancelled) throw const AcquisitionInterrupted();
  }

  Future<T> wait<T>(Future<T> operation, {void Function(T)? onLateValue}) async {
    check();
    // A pending native capture can finish after cancellation. In that case
    // delete its JPEG instead of leaking an unrecorded temporary image.
    final watched = operation.then((T value) {
      if (isCancelled) {
        onLateValue?.call(value);
        throw const AcquisitionInterrupted();
      }
      return value;
    });
    final result = await Future.any<T>(<Future<T>>[
      watched,
      _cancelled.future.then<T>((_) => throw const AcquisitionInterrupted()),
    ]);
    check();
    return result;
  }
}
