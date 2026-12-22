import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';

class PermissionHelper {
  PermissionHelper._();

  /// Ensures and requests required storage permissions (Android 11+ MANAGE_EXTERNAL_STORAGE or legacy STORAGE).
  static Future<bool> requestStoragePermission() async {
    if (!Platform.isAndroid) return true;

    try {
      // 1. Android 11+ (API 30+): Manage External Storage (All files access)
      final manageStatus = await Permission.manageExternalStorage.status;
      if (manageStatus.isGranted) {
        return true;
      }

      // Request manageExternalStorage
      final requestResult = await Permission.manageExternalStorage.request();
      if (requestResult.isGranted) {
        return true;
      }

      // 2. Android 10 and older: legacy Storage permission
      final storageStatus = await Permission.storage.status;
      if (storageStatus.isGranted) {
        return true;
      }

      final storageRequestResult = await Permission.storage.request();
      return storageRequestResult.isGranted;
    } catch (e) {
      debugPrint('Error requesting storage permission: $e');
      return false;
    }
  }

  /// Checks whether permission is already granted without showing a prompt dialog
  static Future<bool> hasStoragePermission() async {
    if (!Platform.isAndroid) return true;
    try {
      if (await Permission.manageExternalStorage.isGranted) return true;
      if (await Permission.storage.isGranted) return true;
      return false;
    } catch (_) {
      return false;
    }
  }
}
