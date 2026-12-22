import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

/// Prevents the Android device screen from turning off (FLAG_KEEP_SCREEN_ON)
/// during heavy background tasks (such as metadata scanning or importing).
class ScreenWakeHelper {
  ScreenWakeHelper._();

  static const MethodChannel _channel =
      MethodChannel('com.metait.fepubreader/screen');

  static int _activeLocks = 0;

  /// Adds or removes a keep-screen-on request.
  /// The screen stays on as long as at least one task is active.
  static Future<void> setKeepScreenOn(bool paalla) async {
    if (!Platform.isAndroid) return;

    if (paalla) {
      _activeLocks++;
      if (_activeLocks > 1) return;
    } else {
      if (_activeLocks <= 0) {
        _activeLocks = 0;
        return;
      }
      _activeLocks--;
      if (_activeLocks > 0) return;
    }

    try {
      await _channel.invokeMethod<void>(
        'setKeepScreenOn',
        {'keepOn': _activeLocks > 0},
      );
    } catch (e) {
      debugPrint('Failed to set keep screen on: $e');
    }
  }
}
