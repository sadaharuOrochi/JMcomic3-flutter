import 'dart:io';

import 'package:jmcomic3/basic/log.dart';
import 'package:permission_handler/permission_handler.dart';

/// Asks for the storage access the shared `/JMC` cache directory needs.
///
/// Android 11+ exposes the whole shared storage only through
/// MANAGE_EXTERNAL_STORAGE; older versions use the normal storage permission.
/// Every failure is swallowed: callers fall back to the app-private directory.
Future<void> requestAndroidStoragePermissions() async {
  if (!Platform.isAndroid) {
    return;
  }
  try {
    if (!await Permission.storage.isGranted) {
      await Permission.storage.request();
    }
  } catch (e) {
    debugPrient('storage permission failed: $e');
  }
  try {
    if (!await Permission.manageExternalStorage.isGranted) {
      await Permission.manageExternalStorage.request();
    }
  } catch (e) {
    debugPrient('manageExternalStorage permission failed: $e');
  }
}
